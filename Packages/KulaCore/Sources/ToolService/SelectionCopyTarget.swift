import AppKit
import Carbon.HIToolbox
import os

/// Only an explicit Quick Action can borrow the clipboard. Keep the request
/// scoped to the original process, window and control.
@MainActor
struct SelectionCopyTarget {
    enum Source: Equatable, Sendable {
        case direct, web, clipboard
    }

    enum EditMenuState: Equatable, Sendable {
        case enabled, disabled, missing
    }

    private static let log = Logger(subsystem: "app.asky", category: "QuickActionSelection")
    private static let distinctInputRoles: Set<String> = [
        kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField",
    ]
    private(set) static var copying = false
    private let application: NSRunningApplication
    private let app: AXUIElement
    private let window: AXUIElement
    private let focus: AXUIElement?
    private let focusRole: String?
    private let range: NSRange?
    private let webArea: AXUIElement?

    static func supportsMenuReplacement(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return [
            "com.tencent.xinWeChat",
            "com.bytedance.macos.feishu",
            "com.electron.lark",
            "com.larksuite.larkApp",
        ].contains(bundleID)
    }

    init?(application: NSRunningApplication, focus: AXUIElement?, range: NSRange?, webArea: AXUIElement? = nil) {
        let app = AXUIElementCreateApplication(application.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.15)
        guard let window = ClipboardPasteTarget.focusedOrMainWindow(of: app) else { return nil }
        self.application = application
        self.app = app
        self.window = window
        self.focus = focus
        self.focusRole = focus.flatMap { ClipboardPasteTarget.attribute($0, kAXRoleAttribute) as? String }
        self.range = range
        self.webArea = webArea ?? focus.flatMap(ClipboardPasteTarget.enclosingWebArea)
    }

    private static func focusedElement(in app: AXUIElement) -> AXUIElement? {
        guard let value = ClipboardPasteTarget.attribute(app, kAXFocusedUIElementAttribute),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let element = value as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.15)
        return element
    }

    private static func isDistinctInputRole(_ role: String?) -> Bool {
        role.map(distinctInputRoles.contains) ?? false
    }

    private func hasOriginalFocus() -> Bool {
        guard application.isActive, !application.isTerminated, AXIsProcessTrusted(),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == application.processIdentifier,
              !IsSecureEventInputEnabled(),
              let current = ClipboardPasteTarget.focusedOrMainWindow(of: app),
              CFEqual(window, current) else { return false }
        let currentFocus = Self.focusedElement(in: app)
        if let currentFocus,
           ClipboardPasteTarget.attribute(currentFocus, kAXSubroleAttribute) as? String == kAXSecureTextFieldSubrole {
            return false
        }
        // Electron/Chromium may populate AXFocusedUIElement asynchronously after capture started.
        guard let focus else { return true }
        if let currentFocus, CFEqual(focus, currentFocus) { return true }
        // Controls with an explicit non-empty numeric selection range must stay focused themselves.
        if let range, range.length > 0 { return false }
        // Canvas and rich DOM editors (Figma, X/Draft.js, ProseMirror) can shift AX focus between
        // non-input containers or a hidden input proxy inside the same AXWebArea.
        guard let webArea else { return false }
        let currentRole = currentFocus.flatMap { ClipboardPasteTarget.attribute($0, kAXRoleAttribute) as? String }
        if Self.isDistinctInputRole(focusRole) && Self.isDistinctInputRole(currentRole) {
            return false
        }
        guard let currentFocus else { return true }
        guard let currentWebArea = ClipboardPasteTarget.enclosingWebArea(of: currentFocus) else { return false }
        return CFEqual(webArea, currentWebArea)
    }

    private func isCurrent() -> Bool {
        guard hasOriginalFocus() else { return false }
        if let range, range.length > 0 {
            guard let focus else { return false }
            return ClipboardPasteTarget.selectionRange(focus) == range
        }
        if let focus, let currentFocus = Self.focusedElement(in: app), CFEqual(focus, currentFocus),
           let currentRange = ClipboardPasteTarget.selectionRange(currentFocus), currentRange.length > 0 {
            return false
        }
        return true
    }

    func read(inWebArea: Bool) async -> String? {
        let bundleID = application.bundleIdentifier
        guard Self.allowsCopy(role: focusRole, range: range, bundleID: bundleID, inWebArea: inWebArea || webArea != nil) else {
            Self.log.notice("Copy skipped: native caret")
            return nil
        }
        // Prefer the application's Copy menu action first (layout- and modifier-independent),
        // then fall back to a synthetic Cmd-C key event if the menu is absent or unresponsive.
        return await Self.read(from: .general, range: range, valid: isCurrent,
                               performCopy: { press("c") }, fallbackCopy: requestCopy)
    }

    static func allowsCopy(role: String?, range: NSRange?, bundleID: String? = nil, inWebArea: Bool = false) -> Bool {
        if inWebArea || role == "AXWebArea" || supportsMenuReplacement(bundleID) { return true }
        guard range?.length == 0 else { return true }
        // Native text controls can copy the whole current line at a zero-length caret,
        // whereas non-text containers (e.g. Figma's focused AXGroup) report (0, 0) placeholders.
        return !isDistinctInputRole(role)
    }

    private func requestCopy() -> Bool { requestShortcut(kVK_ANSI_C) }

    private func requestShortcut(_ key: Int) -> Bool {
        // Use `.privateState` so physically held hotkey modifiers (e.g. Ctrl+Shift) never leak into Cmd-C/Cmd-V,
        // and post to `.cghidEventTap` while verified frontmost because Chromium/Electron ignore `postToPid`.
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: false)
        else { return false }
        guard !Task.isCancelled, isCurrent() else { return false }
        for event in [down, up] {
            event.flags = .maskCommand
            event.setIntegerValueField(.eventSourceUserData, value: ClipboardPasteTarget.syntheticEventUserData)
            event.post(tap: .cghidEventTap)
        }
        return true
    }

    func replace(
        _ original: String,
        with result: String,
        source: Source = .clipboard,
        currentSelection: (() -> String?)? = nil
    ) async -> Bool {
        // The nonactivating panel may still own the keyboard just after orderOut.
        do {
            try await ClipboardPasteTarget.waitForSelectionFocus(valid: hasOriginalFocus)
        } catch { return false }
        return await Self.replace(
            original,
            with: result,
            on: .general,
            range: range,
            valid: isCurrent,
            currentSelection: currentSelection,
            performCopy: { press("c") },
            fallbackCopy: requestCopy,
            performPaste: { press("v", fallbackKey: kVK_ANSI_V) },
            didReplace: {
                guard hasOriginalFocus() else { return false }
                if original.utf8.elementsEqual(result.utf8) { return true }
                if let range, range.length > 0, let focus {
                    let currentRange = ClipboardPasteTarget.selectionRange(focus)
                    return currentRange?.length == 0
                        || currentRange != range
                        || ClipboardPasteTarget.selectionText(in: focus, range: currentRange) != original
                }
                if source == .web, let currentFocus = Self.focusedElement(in: app) {
                    return ClipboardPasteTarget.webSelection(in: currentFocus).text != original
                }
                return true
            }
        )
    }

    static func editMenuState(in app: AXUIElement) -> EditMenuState {
        func children(_ item: AXUIElement) -> [AXUIElement] {
            ClipboardPasteTarget.attribute(item, kAXChildrenAttribute) as? [AXUIElement] ?? []
        }
        guard let bar = ClipboardPasteTarget.attribute(app, kAXMenuBarAttribute),
              CFGetTypeID(bar) == AXUIElementGetTypeID() else { return .missing }
        var sawEditCommand = false
        for top in children(bar as! AXUIElement) {
            guard let menu = children(top).first else { continue }
            for item in children(menu) {
                guard let char = (ClipboardPasteTarget.attribute(item, kAXMenuItemCmdCharAttribute) as? String)?.lowercased(),
                      char == "x" || char == "v",
                      (ClipboardPasteTarget.attribute(item, kAXMenuItemCmdModifiersAttribute) as? Int ?? 0) == 0
                else { continue }
                sawEditCommand = true
                if ClipboardPasteTarget.attribute(item, kAXEnabledAttribute) as? Bool == true {
                    return .enabled
                }
            }
        }
        return sawEditCommand ? .disabled : .missing
    }

    private func press(_ key: String, fallbackKey: Int? = nil) -> Bool {
        let expectedChange = NSPasteboard.general.changeCount
        func children(_ item: AXUIElement) -> [AXUIElement] {
            ClipboardPasteTarget.attribute(item, kAXChildrenAttribute) as? [AXUIElement] ?? []
        }
        func fallbackToShortcut() -> Bool {
            guard let fallbackKey, NSPasteboard.general.changeCount == expectedChange else { return false }
            return requestShortcut(fallbackKey)
        }
        guard let bar = ClipboardPasteTarget.attribute(app, kAXMenuBarAttribute),
              CFGetTypeID(bar) == AXUIElementGetTypeID() else { return fallbackToShortcut() }
        for top in children(bar as! AXUIElement) {
            guard let menu = children(top).first else { continue }
            for item in children(menu) {
                guard (ClipboardPasteTarget.attribute(item, kAXMenuItemCmdCharAttribute) as? String)?.lowercased() == key,
                      (ClipboardPasteTarget.attribute(item, kAXMenuItemCmdModifiersAttribute) as? Int ?? 0) == 0 else { continue }
                // Closed menus may keep a stale disabled Paste state right after transient clipboard updates.
                guard ClipboardPasteTarget.attribute(item, kAXEnabledAttribute) as? Bool == true else {
                    return fallbackToShortcut()
                }
                AXUIElementSetMessagingTimeout(item, 0.25)
                guard isCurrent(), !Task.isCancelled, NSPasteboard.general.changeCount == expectedChange else { return false }
                return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
            }
        }
        // Never post a second paste after attempting AXPress, even on timeout.
        return fallbackToShortcut()
    }

    // Confirm the editor still owns the same selection (via direct/web AX read when available,
    // or a fresh clipboard copy otherwise) immediately before pasting the replacement.
    static func replace(_ original: String, with result: String, on board: NSPasteboard,
                        range: NSRange?, valid: () -> Bool,
                        currentSelection: (() -> String?)? = nil,
                        performCopy: () -> Bool, fallbackCopy: (() -> Bool)? = nil,
                        performPaste: () -> Bool, didReplace: () -> Bool = { true }) async -> Bool {
        let verifiedSelection: String?
        if let directCurrent = currentSelection?() {
            verifiedSelection = directCurrent
        } else {
            verifiedSelection = await read(from: board, range: range, valid: valid, performCopy: performCopy,
                                           fallbackCopy: fallbackCopy)
        }
        guard let current = verifiedSelection,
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
        // Custom/Electron/chat editors can consume the pasteboard asynchronously after Paste returns.
        try? await Task.sleep(for: .milliseconds(200))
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
              !fresh.concealed, !fresh.restoredFromHistory, valid() else {
            log.notice("Copy rejected: clipboard changed, concealed or focus lost")
            return nil
        }
        guard board.pasteboardItems?.count == 1, board.availableType(from: [.fileURL]) == nil,
              let text = board.string(forType: .string), !text.isEmpty,
              board.changeCount == fresh.changeCount else {
            if board.changeCount == expected {
                _ = ClipboardAccess.restorePasteboardSnapshot(snapshot, to: board)
            }
            log.notice("Copy rejected: unsupported non-text clipboard payload")
            return nil
        }
        _ = ClipboardAccess.restorePasteboardSnapshot(snapshot, to: board)
        return Task.isCancelled ? nil : text
    }
}
