import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Captures selected text from the frontmost macOS application (preferring `AXSelectedText`,
/// with opt-in clipboard fallback) and performs clipboard-safe write-back without polluting
/// Asky's clipboard history.
@MainActor
public enum TextSelectionCapture {
    public enum WriteBackMode: Equatable, Sendable {
        case replace
        case insertBelow
    }

    /// Snapshot of all pasteboard items so temporary copy/paste operations restore the user's clipboard cleanly.
    public struct PasteboardBackup: Sendable {
        public struct ItemSnapshot: Sendable {
            public let values: [(type: String, data: Data)]
        }

        public let items: [ItemSnapshot]

        @MainActor
        public static func capture(from pasteboard: NSPasteboard = .general) -> Self {
            let snapshots: [ItemSnapshot] = (pasteboard.pasteboardItems ?? []).compactMap { item in
                var entries: [(type: String, data: Data)] = []
                for type in item.types {
                    if let data = item.data(forType: type) {
                        entries.append((type.rawValue, data))
                    }
                }
                return entries.isEmpty ? nil : ItemSnapshot(values: entries)
            }
            return Self(items: snapshots)
        }

        /// Restores captured items and attaches the history-restore marker so `ClipboardMonitor` ignores the write.
        @MainActor
        @discardableResult
        public func restore(to pasteboard: NSPasteboard = .general) -> Bool {
            pasteboard.clearContents()
            guard !items.isEmpty else {
                ClipboardAccess.markRestoredOnPasteboard(pasteboard)
                return true
            }
            let pbItems: [NSPasteboardItem] = items.map { snapshot in
                let pbItem = NSPasteboardItem()
                for entry in snapshot.values {
                    pbItem.setData(entry.data, forType: NSPasteboard.PasteboardType(entry.type))
                }
                return pbItem
            }
            let ok = pasteboard.writeObjects(pbItems)
            ClipboardAccess.markRestoredOnPasteboard(pasteboard)
            return ok
        }
    }

    /// Determines whether an AX focused element supports replacing selected text directly.
    /// Unlike `ClipboardPasteTarget.classify`, read-only web/PDF text selections (`AXWebArea`,
    /// `AXStaticText`) return `false` so AI Quick Actions degrades its primary action to Copy.
    public static func isEditable(role: String?, enabled: Bool?, selectedTextSettable: Bool) -> Bool {
        if enabled == false { return false }
        if selectedTextSettable { return true }
        guard let role else { return false }
        return [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField"].contains(role)
    }

    /// Safely extracts a UTF-16 `CFRange` substring from an `AXValue` string.
    public static func extractSubstring(from value: String, location: Int, length: Int) -> String? {
        guard location >= 0, length > 0 else { return nil }
        let ns = value as NSString
        guard location <= ns.length, location + length <= ns.length else { return nil }
        return ns.substring(with: NSRange(location: location, length: length))
    }

    /// Composes atomic replacement text for "Insert Below" so the original selection is preserved above the result.
    public static func composeInsertBelowText(original: String, result: String) -> String {
        let trimmedOriginal = original.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedOriginal.isEmpty else { return result }
        let separator = original.hasSuffix("\n") ? "\n" : "\n\n"
        return original + separator + result
    }

    /// Captures the current selection and paste target from the active Asky text view or frontmost external app.
    public static func capture(
        allowClipboardFallback: Bool,
        fallbackTimeout: Duration = .milliseconds(250),
        axTimeout: Duration = .milliseconds(220),
        pasteboard: NSPasteboard = .general
    ) async -> (selection: CapturedSelection, pasteTarget: ClipboardPasteTarget) {
        let pasteTarget = ClipboardPasteTarget.capture()

        // 1. Local Asky NSTextView (when user invokes while typing inside Asky).
        if let window = NSApp.keyWindow,
           let editor = window.firstResponder as? NSTextView,
           editor.window === window {
            let range = editor.selectedRange()
            let selected = extractSubstring(from: editor.string, location: range.location, length: range.length) ?? ""
            let hasText = !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let captured = CapturedSelection(
                text: selected,
                source: hasText ? .accessibility : .none,
                isEditableTarget: editor.isEditable,
                sourceAppName: "Asky",
                sourceBundleID: Bundle.main.bundleIdentifier,
                accessibilityAuthorized: AXIsProcessTrusted(),
                failureReason: hasText ? nil : .noSelection
            )
            return (captured, pasteTarget)
        }

        let frontmost = NSWorkspace.shared.frontmostApplication
        let externalApp = frontmost?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : frontmost
        let appName = externalApp?.localizedName
        let bundleID = externalApp?.bundleIdentifier

        guard AXIsProcessTrusted() else {
            let captured = CapturedSelection(
                text: "",
                source: .none,
                isEditableTarget: false,
                sourceAppName: appName,
                sourceBundleID: bundleID,
                accessibilityAuthorized: false,
                failureReason: .accessibilityPermissionRequired
            )
            return (captured, pasteTarget)
        }

        guard let externalApp else {
            let captured = CapturedSelection(
                text: "",
                source: .none,
                isEditableTarget: false,
                sourceAppName: appName,
                sourceBundleID: bundleID,
                accessibilityAuthorized: true,
                failureReason: .noSelection
            )
            return (captured, pasteTarget)
        }

        let axResult = await readAXSelectionBounded(pid: externalApp.processIdentifier, timeout: axTimeout)
        if let text = axResult.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let captured = CapturedSelection(
                text: text,
                source: .accessibility,
                isEditableTarget: axResult.isEditable,
                sourceAppName: appName,
                sourceBundleID: bundleID,
                accessibilityAuthorized: true,
                failureReason: nil
            )
            return (captured, pasteTarget)
        }

        if allowClipboardFallback {
            if let fallbackText = await captureViaClipboardFallback(
                application: externalApp,
                pasteboard: pasteboard,
                timeout: fallbackTimeout
            ), !fallbackText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let captured = CapturedSelection(
                    text: fallbackText,
                    source: .clipboardFallback,
                    isEditableTarget: axResult.isEditable,
                    sourceAppName: appName,
                    sourceBundleID: bundleID,
                    accessibilityAuthorized: true,
                    failureReason: nil
                )
                return (captured, pasteTarget)
            }
        }

        let failure: SelectionFailureReason = axResult.timedOut
            ? .timeout
            : (allowClipboardFallback ? .noSelection : .fallbackDisabled)
        let captured = CapturedSelection(
            text: "",
            source: .none,
            isEditableTarget: axResult.isEditable,
            sourceAppName: appName,
            sourceBundleID: bundleID,
            accessibilityAuthorized: true,
            failureReason: failure
        )
        return (captured, pasteTarget)
    }

    /// Explicit user-triggered fallback read: temporarily activates the captured external app,
    /// copies its selection while suppressing Asky clipboard history recording, and restores the pasteboard.
    public static func captureClipboardFallbackNow(
        for target: ClipboardPasteTarget,
        timeout: Duration = .milliseconds(250),
        pasteboard: NSPasteboard = .general
    ) async -> String? {
        guard AXIsProcessTrusted(), let app = target.externalApplication, !app.isTerminated else { return nil }
        return await captureViaClipboardFallback(application: app, pasteboard: pasteboard, timeout: timeout)
    }

    /// Writes generated text back to the captured target (`replace` or `insertBelow`) while
    /// suppressing Asky clipboard history recording and restoring the user's previous pasteboard.
    public static func writeBack(
        _ text: String,
        mode: WriteBackMode,
        originalSelection: String,
        to target: ClipboardPasteTarget,
        pasteboard: NSPasteboard = .general,
        restoreDelay: Duration = .milliseconds(180)
    ) async -> ClipboardPasteTarget.Result {
        let payload: String = switch mode {
        case .replace: text
        case .insertBelow: composeInsertBelowText(original: originalSelection, result: text)
        }
        return await withSuppressedPasteboard(pasteboard: pasteboard) { backup in
            guard ClipboardAccess.copyTransient(payload, to: pasteboard) else {
                return .unavailable
            }
            let writtenCount = pasteboard.changeCount
            let result = await target.paste(expectedChangeCount: writtenCount)
            if result == .posted {
                try? await Task.sleep(for: restoreDelay)
            }
            if pasteboard.changeCount == writtenCount {
                backup.restore(to: pasteboard)
            }
            return result
        }
    }

    /// Executes an async pasteboard operation with clipboard history recording suppressed and backup captured.
    public static func withSuppressedPasteboard<T>(
        pasteboard: NSPasteboard = .general,
        operation: (PasteboardBackup) async -> T
    ) async -> T {
        ClipboardAccess.beginSuppressingHistoryRecording()
        let backup = PasteboardBackup.capture(from: pasteboard)
        defer { ClipboardAccess.endSuppressingHistoryRecording() }
        return await operation(backup)
    }

    private static func captureViaClipboardFallback(
        application: NSRunningApplication,
        pasteboard: NSPasteboard,
        timeout: Duration
    ) async -> String? {
        await withSuppressedPasteboard(pasteboard: pasteboard) { backup in
            if NSWorkspace.shared.frontmostApplication?.processIdentifier != application.processIdentifier {
                application.activate()
                try? await Task.sleep(for: .milliseconds(60))
            }
            guard !Task.isCancelled, !application.isTerminated,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == application.processIdentifier else {
                return nil
            }
            let beforeCount = pasteboard.changeCount
            guard postCopyShortcut() else { return nil }

            let clock = ContinuousClock()
            let deadline = clock.now + timeout
            while clock.now < deadline {
                if Task.isCancelled { break }
                if pasteboard.changeCount != beforeCount {
                    let copiedCount = pasteboard.changeCount
                    let copiedText = pasteboard.string(forType: .string)
                    if pasteboard.changeCount == copiedCount {
                        backup.restore(to: pasteboard)
                    }
                    return copiedText
                }
                try? await Task.sleep(for: .milliseconds(25))
            }
            return nil
        }
    }

    private static func postCopyShortcut() -> Bool {
        guard let source = CGEventSource(stateID: .combinedSessionState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: false) else {
            return false
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }

    private struct AXSelectionResult: Sendable {
        let text: String?
        let isEditable: Bool
        let timedOut: Bool
    }

    /// Runs the AXIPC read off the main actor with a hard wall-clock bound so a hung target app never stalls UI.
    private static func readAXSelectionBounded(pid: pid_t, timeout: Duration) async -> AXSelectionResult {
        await withTaskGroup(of: AXSelectionResult.self) { group in
            group.addTask {
                readAXSelectionSync(pid: pid)
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return AXSelectionResult(text: nil, isEditable: false, timedOut: true)
            }
            let first = await group.next() ?? AXSelectionResult(text: nil, isEditable: false, timedOut: true)
            group.cancelAll()
            return first
        }
    }

    private nonisolated static func readAXSelectionSync(pid: pid_t) -> AXSelectionResult {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let focusedRef, CFGetTypeID(focusedRef) == AXUIElementGetTypeID() else {
            return AXSelectionResult(text: nil, isEditable: false, timedOut: false)
        }
        let element = focusedRef as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.15)

        var enabledRef: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(element, kAXEnabledAttribute as CFString, &enabledRef)
        var roleRef: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleRef)
        var settable = DarwinBoolean(false)
        let selectedTextSettable = AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable) == .success
            && settable.boolValue

        let editable = isEditableSync(
            role: roleRef as? String,
            enabled: enabledRef as? Bool,
            selectedTextSettable: selectedTextSettable
        )

        var selectedRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &selectedRef) == .success,
           let selected = selectedRef as? String, !selected.isEmpty {
            return AXSelectionResult(text: selected, isEditable: editable, timedOut: false)
        }

        // Fallback within AX: derive selection from AXValue + AXSelectedTextRange when AXSelectedText is absent.
        var rangeRef: CFTypeRef?
        var valueRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
           let rangeRef, CFGetTypeID(rangeRef) == AXValueGetTypeID(),
           AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valueRef) == .success,
           let fullText = valueRef as? String {
            var range = CFRange()
            if AXValueGetValue(rangeRef as! AXValue, .cfRange, &range),
               range.location != kCFNotFound, range.length > 0,
               let extracted = extractSubstringSync(from: fullText, location: range.location, length: range.length) {
                return AXSelectionResult(text: extracted, isEditable: editable, timedOut: false)
            }
        }

        return AXSelectionResult(text: nil, isEditable: editable, timedOut: false)
    }

    private nonisolated static func isEditableSync(role: String?, enabled: Bool?, selectedTextSettable: Bool) -> Bool {
        if enabled == false { return false }
        if selectedTextSettable { return true }
        guard let role else { return false }
        return [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField"].contains(role)
    }

    private nonisolated static func extractSubstringSync(from value: String, location: Int, length: Int) -> String? {
        guard location >= 0, length > 0 else { return nil }
        let ns = value as NSString
        guard location <= ns.length, location + length <= ns.length else { return nil }
        return ns.substring(with: NSRange(location: location, length: length))
    }
}
