import Carbon.HIToolbox
import AppKit
import ApplicationServices
import os

/// A paste belongs to the native editor or external application focused before history opened.
@MainActor
public struct ClipboardPasteTarget {
    public enum Result: Equatable, Sendable {
        case posted, noInputFocus, accessibilityRequired, unavailable
    }

    public enum FocusState: Equatable, Sendable {
        case input, nonInput, unknown
    }

    private let application: NSRunningApplication?
    private weak var localEditor: NSTextView? = nil
    private weak var localWindow: NSWindow? = nil
    private var isLocal: Bool = false
    public let focusState: FocusState

    public static var unavailable: Self { Self(application: nil, focusState: .nonInput) }
    /// Missing accessibility information is not proof that the app has no input focus.
    public var canPaste: Bool {
        if isLocal { return localInputIsAvailable }
        return focusState != .nonInput && application?.isTerminated == false && AXIsProcessTrusted()
    }

    private var localInputIsAvailable: Bool {
        guard let localEditor, let localWindow else { return false }
        return localWindow.isVisible && localEditor.window === localWindow && localEditor.isEditable
    }

    public static func capture() -> Self {
        // Our nonactivating panels can own keyboard focus while another app is frontmost.
        // Capture the actual native editor before the history panel takes its place.
        if let window = NSApp.keyWindow, window.isVisible {
            guard let editor = window.firstResponder as? NSTextView,
                  editor.isEditable, editor.window === window else { return .unavailable }
            var target = Self(application: nil, focusState: .input)
            target.localEditor = editor
            target.localWindow = window
            target.isLocal = true
            return target
        }
        let frontmost = NSWorkspace.shared.frontmostApplication
        let target = frontmost?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : frontmost
        return Self(application: target, focusState: target.map { focusedInput(in: $0) } ?? .nonInput)
    }

    /// Read only on an explicit snippet action. Do not issue Cmd-C or touch the pasteboard.
    public func selectedText() -> String {
        if isLocal {
            guard localInputIsAvailable, let localEditor, !(localEditor.delegate is NSSecureTextField) else { return "" }
            let range = localEditor.selectedRange()
            guard range.location != NSNotFound, NSMaxRange(range) <= localEditor.string.utf16.count else { return "" }
            return (localEditor.string as NSString).substring(with: range)
        }
        return focusedElement().flatMap { Self.attribute($0, kAXSelectedTextAttribute) as? String } ?? ""
    }

    /// A delayed edit is valid only while the same control still owns the same selection.
    @MainActor
    public struct Selection {
        public let text: String
        public let screenBounds: NSRect?
        /// Chat editors that clear their selection as soon as another window takes keyboard focus.
        public let keepFocused: NSRunningApplication?
        private let write: ((String) async -> Bool)?
        public var canReplace: Bool { write != nil }

        fileprivate init(text: String, screenBounds: NSRect?, keepFocused: NSRunningApplication? = nil,
                         write: ((String) async -> Bool)? = nil) {
            self.keepFocused = keepFocused
            self.screenBounds = screenBounds
            self.text = text
            self.write = write
        }

        public func replace(with result: String) async -> Bool {
            guard !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            return await write?(result) == true
        }

        static func matches(_ text: String, range: NSRange?, current: String, currentRange: NSRange?) -> Bool {
            guard let range, range.length > 0, range == currentRange else { return false }
            return text.utf8.elementsEqual(current.utf8)
        }
    }

    public enum SelectionError: Error { case accessibilityRequired, unavailable, weChatSelectionUnavailable }

    private static let selectionLog = Logger(subsystem: "app.asky", category: "QuickActionSelection")

    public func captureSelection() async throws -> Selection {
        if isLocal {
            guard let editor = localEditor, localInputIsAvailable else { throw SelectionError.unavailable }
            let range = editor.selectedRange()
            let text = selectedText()
            guard !text.isEmpty else { throw SelectionError.unavailable }
            let bounds = editor.firstRect(forCharacterRange: range, actualRange: nil)
            return Selection(text: text, screenBounds: bounds) { [weak editor] result in
                guard let editor, self.localInputIsAvailable, self.localWindow?.isKeyWindow == true,
                      self.localWindow?.firstResponder === editor,
                      Selection.matches(text, range: range, current: self.selectedText(), currentRange: editor.selectedRange())
                else { return false }
                editor.insertText(result, replacementRange: range)
                return true
            }
        }
        guard AXIsProcessTrusted() else { throw SelectionError.accessibilityRequired }
        guard let application, application.isActive, !IsSecureEventInputEnabled() else {
            Self.selectionLog.notice("Selection blocked: missing or inactive target, or secure input")
            throw SelectionError.unavailable
        }
        // Chromium creates the accessibility tree lazily. Ask only on an
        // explicit Quick Action, never during ordinary launcher activation.
        let app = AXUIElementCreateApplication(application.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.15)
        _ = AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        // orderOut returns before the window server hands keyboard focus back.
        // A nonactivating panel can still own it even when isActive is true.
        let originalWindow = Self.attribute(app, kAXFocusedWindowAttribute)
        try await Self.waitForSelectionFocus {
            guard application.isActive, !application.isTerminated, !IsSecureEventInputEnabled(),
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == application.processIdentifier else { return false }
            guard let originalWindow else { return true }
            guard let window = Self.attribute(app, kAXFocusedWindowAttribute) else { return false }
            return CFEqual(window, originalWindow)
        }
        let element = focusedElement()
        let range = element.flatMap(Self.selectionRange)
        let bounds = element.flatMap { Self.bounds(of: range, in: $0) }
        let directText = element.flatMap { Self.selectionText(in: $0, range: range) }
        let keepFocused = SelectionCopyTarget.supportsMenuReplacement(application.bundleIdentifier) ? application : nil
        var editable = DarwinBoolean(false)
        if let element, let text = directText, let range, range.length > 0,
           AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &editable) == .success,
           editable.boolValue {
            return Selection(text: text, screenBounds: bounds, keepFocused: keepFocused) { result in
                do {
                    try await Self.waitForSelectionFocus { application.isActive && !application.isTerminated }
                } catch { return false }
                guard let current = self.focusedElement(),
                      CFEqual(element, current), let currentRange = Self.selectionRange(current),
                      let value = Self.selectionText(in: current, range: currentRange),
                      Selection.matches(text, range: range, current: value, currentRange: currentRange)
                else { return false }
                return AXUIElementSetAttributeValue(current, kAXSelectedTextAttribute as CFString, result as CFString) == .success
            }
        }
        let editor = SelectionCopyTarget(application: application, focus: element, range: range)
        let text: String
        if let directText {
            text = directText
        } else {
            let web = element.map { Self.webSelection(in: $0) }
            if let selected = web?.text {
                text = selected
            } else if let copied = await editor?.read(inWebArea: web?.inWebArea == true) {
                text = copied
            } else {
                let role = element.flatMap { Self.attribute($0, kAXRoleAttribute) as? String } ?? "none"
                Self.selectionLog.notice("No selection: role=\(role, privacy: .public) window=\(editor != nil) web=\(web?.inWebArea == true)")
                if application.bundleIdentifier == "com.tencent.xinWeChat" { throw SelectionError.weChatSelectionUnavailable }
                throw SelectionError.unavailable
            }
        }
        if let editor, keepFocused != nil {
            return Selection(text: text, screenBounds: bounds, keepFocused: keepFocused) { result in
                await editor.replace(text, with: result)
            }
        }
        return Selection(text: text, screenBounds: bounds)
    }

    static func waitForSelectionFocus(valid: () -> Bool,
                                      panelHasFocus: () -> Bool = { NSApp.keyWindow?.isVisible == true }) async throws {
        // Let the editor process the focus event and refresh its selection/menu.
        for _ in 0..<5 {
            try await Task.sleep(for: .milliseconds(60))
            guard valid() else { throw SelectionError.unavailable }
            if !panelHasFocus() { return }
        }
        selectionLog.notice("Selection blocked: Asky still owns keyboard focus")
        throw SelectionError.unavailable
    }

    static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private func focusedElement() -> AXUIElement? {
        guard let application, AXIsProcessTrusted(), !IsSecureEventInputEnabled() else { return nil }
        let app = AXUIElementCreateApplication(application.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.15)
        guard let value = Self.attribute(app, kAXFocusedUIElementAttribute),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let element = value as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.15)
        guard Self.attribute(element, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole else { return nil }
        return element
    }

    private static func parameter(_ name: String, in element: AXUIElement, range: NSRange) -> CFTypeRef? {
        var span = CFRange(location: range.location, length: range.length)
        guard let argument = AXValueCreate(.cfRange, &span) else { return nil }
        return parameter(name, in: element, argument: argument)
    }

    private static func parameter(_ name: String, in element: AXUIElement, argument: CFTypeRef) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, name as CFString, argument, &value) == .success
        else { return nil }
        return value
    }

    struct WebSelection {
        let text: String?
        let inWebArea: Bool
    }

    // WebKit and Chromium may put the marker on the focused node or its
    // enclosing web area. Never search sibling editors or the rest of the page.
    static func webSelection(in element: AXUIElement,
                             read: @MainActor (AXUIElement, String) -> CFTypeRef? = attribute,
                             resolve: @MainActor (String, AXUIElement, CFTypeRef) -> CFTypeRef? = parameter(_:in:argument:)) -> WebSelection {
        var node = element
        for depth in 0..<8 {
            let role = read(node, kAXRoleAttribute) as? String
            if depth == 0 || role == "AXWebArea" {
                if depth > 0, let text = read(node, kAXSelectedTextAttribute) as? String,
                   usableSelection(text) {
                    return WebSelection(text: text, inWebArea: true)
                }
                if let markers = read(node, kAXSelectedTextMarkerRangeAttribute),
                   CFGetTypeID(markers) == AXTextMarkerRangeGetTypeID(),
                   let text = resolve(kAXStringForTextMarkerRangeParameterizedAttribute, node, markers) as? String,
                   usableSelection(text) { return WebSelection(text: text, inWebArea: true) }
            }
            if role == "AXWebArea" { return WebSelection(text: nil, inWebArea: true) }
            guard role != kAXWindowRole,
                  let parent = read(node, kAXParentAttribute),
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            node = parent as! AXUIElement
            AXUIElementSetMessagingTimeout(node, 0.05)
        }
        return WebSelection(text: nil, inWebArea: false)
    }

    private static func usableSelection(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func bounds(of range: NSRange?, in element: AXUIElement) -> NSRect? {
        var rect = CGRect.zero
        guard let range, range.length > 0,
              let value = parameter(kAXBoundsForRangeParameterizedAttribute, in: element, range: range),
              CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetValue(value as! AXValue, .cgRect, &rect),
              !rect.isEmpty, let top = NSScreen.screens.first?.frame.maxY else { return nil }
        rect.origin.y = top - rect.maxY
        return rect
    }

    private static func selectionText(in element: AXUIElement, range: NSRange?) -> String? {
        if let text = attribute(element, kAXSelectedTextAttribute) as? String, usableSelection(text) { return text }
        guard let range, range.length > 0, range.location != NSNotFound else { return nil }
        let plain = parameter(kAXStringForRangeParameterizedAttribute, in: element, range: range) as? String
        if let plain, plain.utf16.count == range.length, usableSelection(plain) { return plain }
        let rich = parameter(kAXAttributedStringForRangeParameterizedAttribute, in: element, range: range) as? NSAttributedString
        if let rich, rich.length == range.length, usableSelection(rich.string) { return rich.string }
        guard let value = attribute(element, kAXValueAttribute) as? String else { return nil }
        return selectedSubstring(in: value, range: range).flatMap { usableSelection($0) ? $0 : nil }
    }

    static func selectedSubstring(in value: String, range: NSRange) -> String? {
        guard range.location >= 0, range.length > 0, range.location <= value.utf16.count,
              range.length <= value.utf16.count - range.location,
              let indices = Range(range, in: value) else { return nil }
        let text = String(value[indices])
        return text.utf16.count == range.length ? text : nil
    }

    /// Check before dismissing the panel so a copy-only fallback can leave it open.
    public func prepare() -> Result {
        if isLocal { return localInputIsAvailable ? .posted : .unavailable }
        guard let application, !application.isTerminated else { return .unavailable }
        guard AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) else {
            return .accessibilityRequired
        }
        return focusState != .nonInput ? .posted : .noInputFocus
    }

    /// Marker attached to synthetic keyboard events posted by Asky so the snippet event tap ignores them.
    public nonisolated static let syntheticEventUserData: Int64 = 0x41534B59

    /// `.posted` means the shortcut was delivered, not that the receiving app accepted its content.
    public func paste(expectedChangeCount: Int) async -> Result {
        await paste(expectedChangeCount: expectedChangeCount, validateFocus: { true })
    }

    /// Pastes and optionally moves the caret left to satisfy a `{cursor}` snippet placeholder.
    public func pasteText(
        expectedChangeCount: Int,
        cursorStepsFromEnd: Int? = nil,
        trailingUTF16Count: Int? = nil
    ) async -> Result {
        let outcome = await paste(expectedChangeCount: expectedChangeCount)
        guard outcome == .posted else { return outcome }
        if isLocal {
            if let localEditor, let trailingUTF16Count, trailingUTF16Count > 0 {
                let current = localEditor.selectedRange()
                let targetLocation = max(0, current.location - trailingUTF16Count)
                localEditor.setSelectedRange(NSRange(location: targetLocation, length: 0))
            }
            return .posted
        }
        if let steps = cursorStepsFromEnd, steps > 0 {
            try? await Task.sleep(for: .milliseconds(45))
            Self.postLeftArrowSteps(steps)
        }
        return .posted
    }

    public static func postLeftArrowSteps(_ steps: Int) {
        let clamped = min(max(steps, 0), 512)
        guard clamped > 0, let source = CGEventSource(stateID: .combinedSessionState) else { return }
        for _ in 0..<clamped {
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: 123, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: 123, keyDown: false) else { break }
            down.flags = []
            up.flags = []
            down.setIntegerValueField(.eventSourceUserData, value: syntheticEventUserData)
            up.setIntegerValueField(.eventSourceUserData, value: syntheticEventUserData)
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
    }

    func paste(expectedChangeCount: Int, validateFocus: @MainActor () -> Bool) async -> Result {
        if isLocal {
            guard !Task.isCancelled, localInputIsAvailable,
                  let localWindow, let localEditor,
                  NSPasteboard.general.changeCount == expectedChangeCount else { return .unavailable }
            localWindow.makeKeyAndOrderFront(nil)
            guard localWindow.makeFirstResponder(localEditor),
                  localWindow.firstResponder === localEditor, validateFocus() else { return .noInputFocus }
            // Dispatch through the editor so composer attachment handling and bindings still run.
            localEditor.paste(nil)
            return .posted
        }
        guard let application, !application.isTerminated else { return .unavailable }
        guard AXIsProcessTrusted() else { return .accessibilityRequired }
        guard focusState != .nonInput else { return .noInputFocus }
        application.activate()
        try? await Task.sleep(for: .milliseconds(80))
        for _ in 0..<10 {
            guard !Task.isCancelled, !application.isTerminated,
                  NSPasteboard.general.changeCount == expectedChangeCount else { return .unavailable }
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == application.processIdentifier {
                guard Self.focusedInput(in: application) != .nonInput, validateFocus() else { return .noInputFocus }
                guard let source = CGEventSource(stateID: .combinedSessionState),
                      let down = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true),
                      let up = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false) else { return .unavailable }
                // Match a physical shortcut after restoring focus. PID delivery bypasses parts of
                // normal key routing in custom/Chromium clients, so it is not used for this path.
                down.flags = .maskCommand
                up.flags = .maskCommand
                down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventUserData)
                up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventUserData)
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == application.processIdentifier,
                      NSPasteboard.general.changeCount == expectedChangeCount else { return .unavailable }
                down.post(tap: .cghidEventTap)
                up.post(tap: .cghidEventTap)
                return .posted
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return .unavailable
    }

    /// WeChat exposes text-bearing elements as AXButton with a readable selection range,
    /// but marks selected text/value as non-settable. This cannot prove editable focus;
    /// preserve an unknown state so custom editors can still receive an explicit paste.
    static func classify(role: String?, enabled: Bool?, selectedTextSettable: Bool,
                         hasSelectionRange: Bool) -> FocusState {
        if enabled == false { return .nonInput }
        if selectedTextSettable { return .input }
        guard let role else { return .unknown }
        if [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role) { return .input }
        return hasSelectionRange ? .unknown : .nonInput
    }

    private static func focusedInput(in application: NSRunningApplication) -> FocusState {
        guard AXIsProcessTrusted() else { return .unknown }
        let app = AXUIElementCreateApplication(application.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.15)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return .unknown }
        let element = value as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.15)
        var enabled: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(element, kAXEnabledAttribute as CFString, &enabled)
        var role: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
        var editable = DarwinBoolean(false)
        let canReplace = AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &editable) == .success
            && editable.boolValue
        return classify(role: role as? String, enabled: enabled as? Bool,
                        selectedTextSettable: canReplace, hasSelectionRange: selectionRange(element) != nil)
    }

    static func selectionRange(_ element: AXUIElement) -> NSRange? {
        var selection: CFTypeRef?
        var range = CFRange()
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &selection) == .success,
              let selection, CFGetTypeID(selection) == AXValueGetTypeID(),
              AXValueGetValue(selection as! AXValue, .cfRange, &range),
              range.location >= 0, range.length >= 0 else { return nil }
        return NSRange(location: range.location, length: range.length)
    }
}
