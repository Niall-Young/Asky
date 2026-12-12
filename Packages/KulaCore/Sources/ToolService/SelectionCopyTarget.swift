import AppKit
import Carbon.HIToolbox
import os

/// Only an explicit Quick Action can borrow the clipboard. Keep the request
/// scoped to the original process, window and control.
@MainActor
struct SelectionCopyTarget {
    private static let log = Logger(subsystem: "app.asky", category: "QuickActionSelection")
    private(set) static var copying = false
    private let application: NSRunningApplication
    private let app: AXUIElement
    private let window: AXUIElement
    private let focus: AXUIElement?
    private let range: NSRange?
    static func supportsMenuReplacement(_ bundleID: String?) -> Bool {
        bundleID == "com.tencent.xinWeChat" || bundleID == "com.bytedance.macos.feishu"
    }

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

    private func hasOriginalFocus() -> Bool {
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
        return true
    }

    private func isCurrent() -> Bool {
        hasOriginalFocus() && focus.flatMap(ClipboardPasteTarget.selectionRange) == range
    }

    func read(inWebArea: Bool) async -> String? {
        let role = focus.flatMap { ClipboardPasteTarget.attribute($0, kAXRoleAttribute) as? String }
        let bundleID = application.bundleIdentifier
        guard Self.allowsCopy(role: role, range: range, bundleID: bundleID, inWebArea: inWebArea) else {
            Self.log.notice("Copy skipped: native caret")
            return nil
        }
        // A Chromium child can report a caret even when its web area owns a DOM
        // selection. Prefer the application's Copy command in custom editors.
        if Self.supportsMenuReplacement(bundleID) || inWebArea {
            return await Self.read(from: .general, range: range, valid: isCurrent,
                                   performCopy: { press("c") }, fallbackCopy: requestCopy)
        }
        return await Self.read(from: .general, range: range, valid: isCurrent, performCopy: requestCopy)
    }

    static func allowsCopy(role: String?, range: NSRange?, bundleID: String? = nil, inWebArea: Bool = false) -> Bool {
        // Feishu reports AXTextArea with a zero-length range and no AXWebArea
        // ancestor even when text is visibly selected. Native editors can copy
        // the whole line at a caret, so keep this exception scoped to chat apps.
        inWebArea || role == "AXWebArea" || range?.length != 0 || supportsMenuReplacement(bundleID)
    }

    private func requestCopy() -> Bool { requestShortcut(kVK_ANSI_C) }

    private func requestShortcut(_ key: Int) -> Bool {
        guard let source = CGEventSource(stateID: .combinedSessionState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: false)
        else { return false }
        guard !Task.isCancelled, isCurrent() else { return false }
        for event in [down, up] {
            event.flags = .maskCommand
            event.setIntegerValueField(.eventSourceUserData, value: ClipboardPasteTarget.syntheticEventUserData)
            event.postToPid(application.processIdentifier)
        }
        return true
    }

    func replace(_ original: String, with result: String) async -> Bool {
        guard Self.supportsMenuReplacement(application.bundleIdentifier) else { return false }
        // The nonactivating panel may still own the keyboard just after orderOut.
        do {
            try await ClipboardPasteTarget.waitForSelectionFocus(valid: hasOriginalFocus)
        } catch { return false }
        return await Self.replace(original, with: result, on: .general, range: range, valid: isCurrent,
                                  performCopy: { press("c") }, fallbackCopy: requestCopy,
                                  performPaste: { press("v", fallbackKey: kVK_ANSI_V) },
                                  didReplace: {
                                      guard let range, range.length > 0, let focus else { return true }
                                      return hasOriginalFocus() && ClipboardPasteTarget.selectionRange(focus)?.length == 0
                                  })
    }

    private func press(_ key: String, fallbackKey: Int? = nil) -> Bool {
        let expectedChange = NSPasteboard.general.changeCount
        func children(_ item: AXUIElement) -> [AXUIElement] {
            ClipboardPasteTarget.attribute(item, kAXChildrenAttribute) as? [AXUIElement] ?? []
        }
        func missingMenu() -> Bool {
            guard let fallbackKey, NSPasteboard.general.changeCount == expectedChange else { return false }
            return requestShortcut(fallbackKey)
        }
        guard let bar = ClipboardPasteTarget.attribute(app, kAXMenuBarAttribute),
              CFGetTypeID(bar) == AXUIElementGetTypeID() else { return missingMenu() }
        for top in children(bar as! AXUIElement) {
            guard let menu = children(top).first else { continue }
            for item in children(menu) {
                guard (ClipboardPasteTarget.attribute(item, kAXMenuItemCmdCharAttribute) as? String)?.lowercased() == key,
                      ClipboardPasteTarget.attribute(item, kAXMenuItemCmdModifiersAttribute) as? Int == 0 else { continue }
                guard ClipboardPasteTarget.attribute(item, kAXEnabledAttribute) as? Bool == true else { return false }
                AXUIElementSetMessagingTimeout(item, 0.25)
                guard isCurrent(), !Task.isCancelled, NSPasteboard.general.changeCount == expectedChange else { return false }
                return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
            }
        }
        // Never post a second paste after attempting AXPress, even on timeout.
        return missingMenu()
    }

    // An editor without AXSelectedText must prove it still has the same selection
    // by producing a fresh copy immediately before the paste.
    static func replace(_ original: String, with result: String, on board: NSPasteboard,
                        range: NSRange?, valid: () -> Bool,
                        performCopy: () -> Bool, fallbackCopy: (() -> Bool)? = nil,
                        performPaste: () -> Bool, didReplace: () -> Bool = { true }) async -> Bool {
        guard let current = await read(from: board, range: range, valid: valid, performCopy: performCopy,
                                       fallbackCopy: fallbackCopy),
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
        // A successful AXPress can leave the selection untouched. Give delayed
        // editors time to consume the clipboard without dispatching Paste twice.
        for _ in 0..<6 {
            if didReplace() { return true }
            guard !Task.isCancelled, board.changeCount == temporary else { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return didReplace()
    }

    static func read(from board: NSPasteboard, range: NSRange?,
                     valid: () -> Bool, performCopy: () -> Bool,
                     fallbackCopy: (() -> Bool)? = nil) async -> String? {
        guard !copying, !Task.isCancelled, valid(),
              let previous = ClipboardAccess.gate(from: board), !previous.concealed else { return nil }
        copying = true
        defer { copying = false }
        let snapshot = ClipboardAccess.capturePasteboardSnapshot(from: board)
        guard ClipboardAccess.isComplete(snapshot, on: board),
              !Task.isCancelled, valid(), board.changeCount == previous.changeCount else {
            log.notice("Copy skipped: clipboard incomplete or target changed")
            return nil
        }

        // AXPress may succeed without dispatching Copy to the editor. Retry only
        // if nothing was published, keeping the same snapshot and focus guards.
        let expected = previous.changeCount &+ 1
        func waitForCopy() async {
            let deadline = ContinuousClock.now.advanced(by: .milliseconds(600))
            while ContinuousClock.now < deadline {
                let count = board.changeCount
                if count != previous.changeCount {
                    if count != expected || board.availableType(from: [.string]) != nil { return }
                }
                do { try await Task.sleep(for: .milliseconds(15)) } catch { return }
            }
        }
        let requested = performCopy()
        if requested { await waitForCopy() }
        if let fallbackCopy, board.changeCount == previous.changeCount {
            guard !Task.isCancelled, valid(), board.changeCount == previous.changeCount else { return nil }
            log.notice("Copy menu unavailable or unchanged, trying original process")
            guard fallbackCopy() else { return nil }
            await waitForCopy()
        } else if !requested {
            return nil
        }
        guard board.changeCount != previous.changeCount else {
            log.notice("No clipboard update after Copy")
            return nil
        }
        // An intervening copy belongs to the user. Neither consume nor overwrite it.
        guard let fresh = ClipboardAccess.gate(from: board), fresh.changeCount == expected,
              !fresh.concealed, !fresh.restoredFromHistory, valid(),
              board.pasteboardItems?.count == 1, board.availableType(from: [.fileURL]) == nil,
              let text = board.string(forType: .string), !text.isEmpty,
              board.changeCount == fresh.changeCount else {
            log.notice("Copy rejected: clipboard changed, unsupported data or focus lost")
            return nil
        }
        if let range, range.length > 0, text.utf16.count != range.length {
            log.notice("Copy rejected: selection length mismatch")
            return nil
        }
        _ = ClipboardAccess.restorePasteboardSnapshot(snapshot, to: board)
        return Task.isCancelled ? nil : text
    }
}
