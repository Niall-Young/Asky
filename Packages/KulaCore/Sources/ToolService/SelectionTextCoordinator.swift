import AppKit
import ApplicationServices
import Contracts

/// Captures selected text from the active native editor or external macOS application via Accessibility
/// (`AXSelectedText` / `AXStringForRange`), optionally performs an explicit clipboard-copy fallback with
/// pasteboard backup & history suppression, and applies AI Quick Action results back to editable targets.
@MainActor
public struct SelectionCaptureContext {
    public enum SelectionSource: Equatable, Sendable {
        case accessibility
        case localEditor
        case clipboardFallback
        case manual
        case none
    }

    public enum ApplyMode: Equatable, Sendable {
        case replace
        case insertBelow
    }

    public var selectedText: String
    public var selectionSource: SelectionSource
    public let editability: QuickActionTargetEditability
    public let accessibilityTrusted: Bool
    public let sourceAppName: String?
    public let sourceBundleID: String?

    private let externalApplication: NSRunningApplication?
    private weak var localEditor: NSTextView?
    private weak var localWindow: NSWindow?
    private let localSelectedRange: NSRange
    private let isLocal: Bool
    private let pasteTarget: ClipboardPasteTarget

    public static var empty: Self {
        Self(
            selectedText: "",
            selectionSource: .none,
            editability: .readOnly,
            accessibilityTrusted: AXIsProcessTrusted(),
            sourceAppName: nil,
            sourceBundleID: nil,
            externalApplication: nil,
            localEditor: nil,
            localWindow: nil,
            localSelectedRange: NSRange(location: 0, length: 0),
            isLocal: false,
            pasteTarget: .unavailable
        )
    }

    public var hasTarget: Bool {
        if isLocal {
            guard let localEditor, let localWindow else { return false }
            return localWindow.isVisible && localEditor.window === localWindow
        }
        return externalApplication?.isTerminated == false
    }

    public var canPasteBack: Bool {
        if isLocal {
            guard let localEditor, let localWindow else { return false }
            return localWindow.isVisible && localEditor.window === localWindow && localEditor.isEditable
        }
        return hasTarget && accessibilityTrusted && editability.allowsPasteBack
    }

    public var canAttemptClipboardFallback: Bool {
        !isLocal && hasTarget && accessibilityTrusted
    }

    public var primaryOperation: QuickActionPrimaryOperation {
        QuickActionSessionLogic.primaryOperation(
            editability: canPasteBack ? editability : .readOnly,
            hasTargetAppOrEditor: hasTarget,
            isManualInputOnly: selectionSource == .manual || selectionSource == .none
        )
    }

    /// Captures the currently focused editor or frontmost external application without blocking the main thread.
    /// Uses short AX messaging timeouts (`0.15s`) so unresponsive target apps fail fast.
    public static func capture(preferredExternalPID: pid_t? = nil) -> Self {
        let trusted = AXIsProcessTrusted()

        if preferredExternalPID == nil,
           let window = NSApp.keyWindow,
           let editor = window.firstResponder as? NSTextView,
           editor.window === window {
            let range = editor.selectedRange()
            let nsString = editor.string as NSString
            let safeRange = NSIntersectionRange(range, NSRange(location: 0, length: nsString.length))
            let text = safeRange.length > 0 ? nsString.substring(with: safeRange) : ""
            return Self(
                selectedText: text,
                selectionSource: text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .none : .localEditor,
                editability: editor.isEditable ? .editable : .readOnly,
                accessibilityTrusted: trusted,
                sourceAppName: Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Asky",
                sourceBundleID: Bundle.main.bundleIdentifier,
                externalApplication: nil,
                localEditor: editor,
                localWindow: window,
                localSelectedRange: safeRange,
                isLocal: true,
                pasteTarget: ClipboardPasteTarget.capture()
            )
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let targetApp: NSRunningApplication? = {
            if let pid = preferredExternalPID, pid != ownPID,
               let resolved = NSRunningApplication(processIdentifier: pid), !resolved.isTerminated {
                return resolved
            }
            let frontmost = NSWorkspace.shared.frontmostApplication
            guard frontmost?.processIdentifier != ownPID else { return nil }
            return frontmost
        }()

        guard let targetApp, !targetApp.isTerminated else {
            return .empty
        }

        let pasteTarget = ClipboardPasteTarget.capture()
        guard trusted else {
            return Self(
                selectedText: "",
                selectionSource: .none,
                editability: .unknown,
                accessibilityTrusted: false,
                sourceAppName: targetApp.localizedName,
                sourceBundleID: targetApp.bundleIdentifier,
                externalApplication: targetApp,
                localEditor: nil,
                localWindow: nil,
                localSelectedRange: NSRange(location: 0, length: 0),
                isLocal: false,
                pasteTarget: pasteTarget
            )
        }

        let probe = SelectionTextCoordinator.probeAccessibility(in: targetApp)
        let hasText = !probe.selectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return Self(
            selectedText: probe.selectedText,
            selectionSource: hasText ? .accessibility : .none,
            editability: probe.editability,
            accessibilityTrusted: true,
            sourceAppName: targetApp.localizedName,
            sourceBundleID: targetApp.bundleIdentifier,
            externalApplication: targetApp,
            localEditor: nil,
            localWindow: nil,
            localSelectedRange: NSRange(location: 0, length: 0),
            isLocal: false,
            pasteTarget: pasteTarget
        )
    }

    /// Explicitly authorized fallback: synthesizes `Cmd+C` in the captured external application while
    /// suppressing Asky clipboard history recording, reads the selected string, and restores the user's
    /// original pasteboard intact.
    public func readSelectionViaClipboardFallback(pasteboard: NSPasteboard = .general) async -> String? {
        guard !isLocal, let application = externalApplication, !application.isTerminated,
              AXIsProcessTrusted() else { return nil }

        ClipboardAccess.beginTransientOperation()
        let backup = ClipboardAccess.PasteboardBackup.capture(from: pasteboard)
        let beforeCount = pasteboard.changeCount
        var copiedChangeCount: Int?
        var extracted: String?

        defer {
            if let copied = copiedChangeCount, pasteboard.changeCount == copied {
                _ = backup.restore(to: pasteboard)
            }
            ClipboardAccess.endTransientOperation(for: pasteboard)
        }

        if NSWorkspace.shared.frontmostApplication?.processIdentifier != application.processIdentifier {
            application.activate()
            for _ in 0..<8 {
                guard !Task.isCancelled, !application.isTerminated else { return nil }
                if NSWorkspace.shared.frontmostApplication?.processIdentifier == application.processIdentifier { break }
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        guard !Task.isCancelled,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == application.processIdentifier else {
            return nil
        }

        guard let source = CGEventSource(stateID: .combinedSessionState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: 8, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 8, keyDown: false) else {
            return nil
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)

        // Wait up to 220ms for the target app to populate the pasteboard.
        for _ in 0..<11 {
            try? await Task.sleep(for: .milliseconds(20))
            guard !Task.isCancelled else { return nil }
            let current = pasteboard.changeCount
            if current != beforeCount {
                copiedChangeCount = current
                extracted = pasteboard.string(forType: .string)
                break
            }
        }

        let trimmed = extracted?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : extracted
    }

    /// Applies generated text back into the captured target (replacing the selection or inserting below it).
    /// Protects the user's clipboard and prevents dirty entries in Asky's clipboard history.
    public func applyText(
        _ generatedText: String,
        mode: ApplyMode,
        originalSelection: String,
        pasteboard: NSPasteboard = .general
    ) async -> ClipboardPasteTarget.Result {
        let payload: String = switch mode {
        case .replace:
            generatedText
        case .insertBelow:
            QuickActionSessionLogic.insertBelowPayload(
                originalSelection: originalSelection,
                generatedText: generatedText
            )
        }

        if isLocal {
            guard let localEditor, let localWindow,
                  localWindow.isVisible, localEditor.window === localWindow,
                  localEditor.isEditable else { return .unavailable }
            localWindow.makeKeyAndOrderFront(nil)
            guard localWindow.makeFirstResponder(localEditor),
                  localWindow.firstResponder === localEditor else { return .noInputFocus }
            let length = (localEditor.string as NSString).length
            let range = NSIntersectionRange(localSelectedRange, NSRange(location: 0, length: length))
            localEditor.setSelectedRange(range)
            localEditor.insertText(payload, replacementRange: range)
            return .posted
        }

        guard canPasteBack else {
            return accessibilityTrusted ? .noInputFocus : .accessibilityRequired
        }
        let prepared = pasteTarget.prepare()
        guard prepared == .posted else { return prepared }

        return await SelectionTextCoordinator.withTransientPasteboardText(
            payload,
            pasteboard: pasteboard,
            restoreDelay: .milliseconds(180)
        ) { expectedChangeCount in
            await pasteTarget.paste(expectedChangeCount: expectedChangeCount)
        }
    }
}

/// Low-level Accessibility probing and transient pasteboard coordination helpers (unit-testable).
@MainActor
public enum SelectionTextCoordinator {
    public struct AccessibilityProbe: Equatable, Sendable {
        public let selectedText: String
        public let editability: QuickActionTargetEditability

        public init(selectedText: String, editability: QuickActionTargetEditability) {
            self.selectedText = selectedText
            self.editability = editability
        }
    }

    /// Classifies whether an Accessibility element can safely accept pasted text replacement.
    /// Explicitly treats web document / static text elements as `.readOnly` even when a text selection range exists.
    public static func classifyEditability(
        role: String?,
        enabled: Bool?,
        selectedTextSettable: Bool,
        hasSelectionRange: Bool
    ) -> QuickActionTargetEditability {
        if enabled == false { return .readOnly }
        if selectedTextSettable { return .editable }
        guard let role else { return .unknown }
        if [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role) {
            return .editable
        }
        let readOnlyRoles: Set<String> = [
            kAXStaticTextRole,
            "AXWebArea",
            "AXLink",
            kAXGroupRole,
            kAXScrollAreaRole,
            kAXImageRole,
            "AXHeading",
            "AXPDFView",
        ]
        if readOnlyRoles.contains(role) {
            return .readOnly
        }
        return hasSelectionRange ? .unknown : .readOnly
    }

    /// Executes an async paste operation using a temporary transient pasteboard write, then restores the
    /// user's original pasteboard if nothing else overwrote it in the meantime. Always suppresses Asky
    /// clipboard history recording across the entire lifecycle.
    public static func withTransientPasteboardText<T>(
        _ text: String,
        pasteboard: NSPasteboard = .general,
        restoreDelay: Duration = .milliseconds(180),
        operation: @MainActor (Int) async -> T
    ) async -> T {
        ClipboardAccess.beginTransientOperation()
        let backup = ClipboardAccess.PasteboardBackup.capture(from: pasteboard)
        let wrote = ClipboardAccess.copyTransient(text, to: pasteboard)
        let tempChangeCount = pasteboard.changeCount

        let result = await operation(tempChangeCount)
        if wrote, restoreDelay > .zero {
            try? await Task.sleep(for: restoreDelay)
        }
        if wrote, pasteboard.changeCount == tempChangeCount {
            _ = backup.restore(to: pasteboard)
        }
        ClipboardAccess.endTransientOperation(for: pasteboard)
        return result
    }

    static func probeAccessibility(in application: NSRunningApplication) -> AccessibilityProbe {
        let appElement = AXUIElementCreateApplication(application.processIdentifier)
        AXUIElementSetMessagingTimeout(appElement, 0.15)

        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let focusedRef, CFGetTypeID(focusedRef) == AXUIElementGetTypeID() else {
            return AccessibilityProbe(selectedText: "", editability: .unknown)
        }

        let element = focusedRef as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.15)

        var enabledRef: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(element, kAXEnabledAttribute as CFString, &enabledRef)
        var roleRef: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleRef)

        var editable = DarwinBoolean(false)
        let settable = AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &editable) == .success
            && editable.boolValue

        var rangeRef: CFTypeRef?
        let rangeStatus = AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeRef)
        var cfRange = CFRange()
        let hasRange = rangeStatus == .success && rangeRef.map {
            CFGetTypeID($0) == AXValueGetTypeID()
                && AXValueGetValue($0 as! AXValue, .cfRange, &cfRange)
                && cfRange.location != kCFNotFound
        } == true

        var selectedText = ""
        var selectedRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &selectedRef) == .success,
           let direct = selectedRef as? String, !direct.isEmpty {
            selectedText = direct
        } else if hasRange, cfRange.length > 0, let rangeRef {
            var parameterizedRef: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(
                element,
                kAXStringForRangeParameterizedAttribute as CFString,
                rangeRef,
                &parameterizedRef
            ) == .success, let ranged = parameterizedRef as? String, !ranged.isEmpty {
                selectedText = ranged
            }
        }

        let editability = classifyEditability(
            role: roleRef as? String,
            enabled: enabledRef as? Bool,
            selectedTextSettable: settable,
            hasSelectionRange: hasRange
        )
        return AccessibilityProbe(selectedText: selectedText, editability: editability)
    }
}
